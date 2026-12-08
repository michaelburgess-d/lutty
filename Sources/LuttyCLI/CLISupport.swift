import Foundation
import LuttyCore
import LuttyComposite

/// Parses a CLI boolean option accepting `true`/`yes`/`on`/`1` and `false`/`no`/`off`/`0`.
func parseCLIBool(_ raw: String, option: String, command: Invocation? = nil, isFlag: Bool = true) throws -> Bool {
    _ = command
    switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "true", "yes", "on", "1":
        return true
    case "false", "no", "off", "0":
        return false
    default:
        let label = (!isFlag || option.hasPrefix("--")) ? option : "--\(option)"
        throw CLIError.usage("\(label) must be true or false.")
    }
}

/// Validates and normalizes a CLI hex color option.
/// - When `withHash` is `true`, validates `#RGB`, `#RRGGBB`, or `#RRGGBBAA` via `CompositeRenderer.parseHexColor`
///   and returns the trimmed hex string with a leading `#`.
/// - When `withHash` is `false`, validates a six-digit RGB hex color (with optional leading `#`) and returns
///   the lowercase six-digit string without `#`.
func parseCLIHexColor(
    _ raw: String,
    option: String,
    command: Invocation? = nil,
    withHash: Bool = true
) throws -> String {
    _ = command
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let label = option.hasPrefix("--") ? option : "--\(option)"
    if withHash {
        guard CompositeRenderer.parseHexColor(trimmed) != nil else {
            throw CLIError.usage("\(label) must be a valid hex color (#RGB, #RRGGBB, or #RRGGBBAA); got '\(raw)'.")
        }
        return trimmed.hasPrefix("#") ? trimmed : "#\(trimmed)"
    }
    let hex = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
    guard hex.utf8.count == 6,
          hex.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
        throw CLIError.usage("\(option) must be a six-digit RGB hex color.")
    }
    return hex.lowercased()
}

extension WorkspaceState {
    /// Resolves the source-native timestamp for a video CLI command, preferring `--time`, then `fallback`,
    /// then the active transport playhead (when `file == current`) or `0` mapped through `TimelineEdits`.
    func resolveSourceTime(
        command: Invocation,
        source: URL,
        file: String,
        decision: Decision,
        fallback: Double? = nil
    ) async throws -> Double? {
        guard GradeEngine.isVideo(source) else { return nil }
        let info = try await GradeEngine.videoInfo(source)
        let timeline = decision.timeline ?? TimelineEdits()
        if let rawTime = command["time"] {
            let editedTime = try command.number(rawTime, in: 0...86_400, label: "time")
            guard let mapped = timeline.sourceTime(at: editedTime, sourceDuration: info.duration) else {
                throw CLIError.usage("The requested time falls outside playable video or inside a gap.")
            }
            return mapped
        }
        if let fallback { return fallback }
        let editedTime = file == current ? transport.time : 0
        return timeline.sourceTime(at: editedTime, sourceDuration: info.duration)
            ?? timeline.segments(sourceDuration: info.duration).first(where: { !$0.isGap })?.sourceStart
            ?? 0
    }
}

import Foundation
import LuttyCore

/// CLI handlers for `media clock list`, `media clock match REFERENCE OTHER`, and `media clock reset`.
enum MediaClockCommands {
    static func run(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        switch command.command.id {
        case "media clock list":
            let clocks = state.resolvedCameraClocks
            let items = clocks.offsets.keys.sorted().map { key -> [String: Any] in
                ["camera": key, "offsetSeconds": clocks.offsets[key] ?? 0]
            }
            return (["offsets": clocks.offsets, "items": items, "count": clocks.offsets.count], nil)

        case "media clock match":
            let referencePath = try state.item(command.arguments[0])
            let otherPath = try state.item(command.arguments[1])
            let refURL = URL(fileURLWithPath: referencePath)
            let otherURL = URL(fileURLWithPath: otherPath)
            let refMeta: MediaMetadata
            let otherMeta: MediaMetadata
            do {
                refMeta = try await MediaMetadataReader.read(refURL)
                otherMeta = try await MediaMetadataReader.read(otherURL)
            } catch {
                throw CLIError.failed("E_MEDIA", "Could not read camera metadata: \(error.localizedDescription)")
            }
            let before = state.resolvedCameraClocks
            let result: CameraClocks.MatchResult
            do {
                result = try before.matching(reference: .init(refMeta), other: .init(otherMeta))
            } catch let error as CameraClocks.MatchError {
                throw CLIError.failed("E_MEDIA", error.reason)
            }
            var updated = state
            updated.cameraClocks = result.clocks.stored
            let output: [String: Any] = [
                "reference": referencePath,
                "other": otherPath,
                "camera": result.cameraKey,
                "cameraName": result.cameraName,
                "offsetSeconds": result.offsetSeconds,
                "message": result.message,
                "offsets": result.clocks.offsets,
            ]
            return (output, result.clocks != before ? updated : nil)

        case "media clock reset":
            let before = state.resolvedCameraClocks
            var updated = state
            updated.cameraClocks = nil
            let output: [String: Any] = [
                "cleared": before.offsets.count,
                "offsets": [:] as [String: Double],
            ]
            return (output, before.isEmpty ? nil : updated)

        default:
            throw CLIError.usage("Unknown media clock command.")
        }
    }
}

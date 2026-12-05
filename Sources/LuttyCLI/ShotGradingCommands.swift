import CoreFoundation
import CoreMedia
import Foundation
import LuttyCore

/// Dormant Plan 30 CLI handler for manual per-shot Picture grading.
///
/// Registration and dispatch remain intentionally dormant until read-only CLI surfaces
/// (`Contract.swift`, `LuttyCLI.swift`, `WorkspaceOperation.swift`, `AutomationCommands.swift`,
/// and `ExportRunner.swift`) are wired together without partial-path bypasses:
/// - `Contract.swift`: register `shots grade list`, `shots grade show`, `shots grade set`, `shots grade reset`
///   (all with `nameWords: 3`).
/// - `LuttyCLI.swift`: treat `shots grade list`, `shots grade show`, and `--dry-run` invocations of
///   `shots grade set` / `shots grade reset` as read-only workspace operations.
/// - `WorkspaceOperation.swift`: dispatch those four command IDs to `ShotGradingCommands.run(_:state:)`,
///   and sync `decision.shotGrades` in `editTimeline()` + forward `pictureOwner` in `exportPreview()`.
enum ShotGradingCommands {
    struct ShotDescriptor {
        let index: Int
        let sectionID: UUID
        let startSeconds: Double
        let endSeconds: Double
        let hasFreezeHold: Bool
    }

    static func run(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        let id = command.command.id
        let file = try state.item(command["file"])
        let url = URL(fileURLWithPath: file)
        guard GradeEngine.isVideo(url) else {
            throw CLIError.usage("Per-shot Picture grading requires a video.")
        }
        var decision = state.decision(file)
        let timeline = decision.timeline ?? TimelineEdits()
        let shots = try await resolvedShots(for: url, timeline: timeline)

        switch id {
        case "shots grade list":
            let grade = try decision.grade(library: state.styleURLs)
            return ([
                "file": file,
                "shots": try shots.map { try shotPayload($0, grade: grade) },
            ], nil)

        case "shots grade show":
            let grade = try decision.grade(library: state.styleURLs)
            let selector = command.arguments.first ?? command["shot"]
            if let selector {
                let shot = try resolveShot(selector, in: shots)
                return ([
                    "file": file,
                    "shot": try shotPayload(shot, grade: grade),
                ], nil)
            }
            return ([
                "file": file,
                "shots": try shots.map { try shotPayload($0, grade: grade) },
            ], nil)

        case "shots grade set":
            guard command.arguments.count >= 2 else {
                throw CLIError.usage("Provide a shot ID or 1-based index and a JSON delta object.")
            }
            let shot = try resolveShot(command.arguments[0], in: shots)
            let patch = try parseDeltaPatch(command.arguments[1])
            let dryRun = command["dry-run"] != nil
            var shotGrades = decision.shotGrades ?? ShotGrades()
            var delta = shotGrades.pictureDelta(for: shot.sectionID) ?? ShotPictureDelta()
            for (control, value) in patch {
                do {
                    try delta.set(value, for: control)
                } catch {
                    throw CLIError.usage(error.localizedDescription)
                }
            }
            do {
                try shotGrades.setPictureDelta(delta.isEmpty ? nil : delta, for: shot.sectionID)
            } catch {
                throw CLIError.usage(error.localizedDescription)
            }
            let normalized: ShotGrades? = shotGrades.isEmpty ? nil : shotGrades
            let changed = decision.shotGrades != normalized
            decision.shotGrades = normalized
            let grade = try decision.grade(library: state.styleURLs)
            var next = state
            if changed { next.decisions[file] = decision }
            return ([
                "file": file,
                "dryRun": dryRun,
                "shot": try shotPayload(shot, grade: grade),
            ], changed && !dryRun ? next : nil)

        case "shots grade reset":
            let resetAll = command["all"] != nil
            let selector = command.arguments.first ?? command["shot"]
            guard resetAll != (selector != nil) else {
                throw CLIError.usage("Choose either a shot ID/index or --all.")
            }
            let dryRun = command["dry-run"] != nil
            var shotGrades = decision.shotGrades ?? ShotGrades()
            let resetIDs: [String]
            if resetAll {
                resetIDs = shots.filter { shotGrades.pictureDelta(for: $0.sectionID) != nil }.map(\.sectionID.uuidString)
                shotGrades.resetAllPictureDeltas()
            } else if let selector {
                let shot = try resolveShot(selector, in: shots)
                resetIDs = shotGrades.pictureDelta(for: shot.sectionID) != nil ? [shot.sectionID.uuidString] : []
                shotGrades.resetPictureDelta(for: shot.sectionID)
            } else {
                resetIDs = []
            }
            let normalized: ShotGrades? = shotGrades.isEmpty ? nil : shotGrades
            let changed = decision.shotGrades != normalized
            decision.shotGrades = normalized
            let grade = try decision.grade(library: state.styleURLs)
            var next = state
            if changed { next.decisions[file] = decision }
            return ([
                "file": file,
                "dryRun": dryRun,
                "reset": resetIDs,
                "shots": try shots.map { try shotPayload($0, grade: grade) },
            ], changed && !dryRun ? next : nil)

        default:
            throw CLIError.usage("Unsupported shot grading command: \(id)")
        }
    }

    static func resolvedShots(for url: URL, timeline: TimelineEdits) async throws -> [ShotDescriptor] {
        let frames = try await VideoFrameTimeline.load(from: url)
        let segments: [TimelineSegment]
        if timeline.hasRetimeEdits {
            guard !MediaFormats.isMatroska(url) else {
                throw CLIError.usage("Retimed shot grading does not support MKV input.")
            }
            segments = try await frames.retimedSegments(for: timeline)
        } else {
            segments = try await frames.snappedSegments(for: timeline)
        }
        var order: [UUID] = []
        var bounds: [UUID: (start: Double, end: Double, hasFreeze: Bool)] = [:]
        for segment in segments where !segment.isGap {
            let sectionID = segment.sectionID
            if var existing = bounds[sectionID] {
                existing.start = min(existing.start, segment.start)
                existing.end = max(existing.end, segment.end)
                existing.hasFreeze = existing.hasFreeze || segment.isFreeze
                bounds[sectionID] = existing
            } else {
                order.append(sectionID)
                bounds[sectionID] = (segment.start, segment.end, segment.isFreeze)
            }
        }
        return order.enumerated().compactMap { offset, sectionID in
            guard let span = bounds[sectionID] else { return nil }
            return ShotDescriptor(
                index: offset + 1,
                sectionID: sectionID,
                startSeconds: span.start,
                endSeconds: span.end,
                hasFreezeHold: span.hasFreeze
            )
        }
    }

    static func resolveShot(_ selector: String, in shots: [ShotDescriptor]) throws -> ShotDescriptor {
        let trimmed = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = UUID(uuidString: trimmed) {
            if let match = shots.first(where: { $0.sectionID == id }) {
                return match
            }
            throw CLIError.usage("No kept shot with section ID \(trimmed).")
        }
        if let index = Int(trimmed), index >= 1, index <= shots.count {
            return shots[index - 1]
        }
        throw CLIError.usage("Choose a kept shot by section UUID or 1-based index (1...\(shots.count)).")
    }

    static func parseDeltaPatch(_ rawJSON: String) throws -> [ShotPictureDelta.Control: Double?] {
        let data = Data(rawJSON.utf8)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CLIError.usage("Shot Picture delta must be a JSON object.")
        }
        guard !object.isEmpty else {
            throw CLIError.usage("Provide at least one Picture slider delta.")
        }
        var parsed: [ShotPictureDelta.Control: Double?] = [:]
        for (key, value) in object {
            guard let control = ShotPictureDelta.Control(rawValue: key) else {
                let allowed = ShotPictureDelta.Control.allCases.map(\.rawValue).joined(separator: ", ")
                throw CLIError.usage("Unknown shot Picture control '\(key)'. Allowed controls: \(allowed).")
            }
            if value is NSNull {
                parsed[control] = nil
                continue
            }
            guard let number = value as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID() else {
                throw CLIError.usage("Shot Picture delta for '\(key)' must be a finite number or null.")
            }
            let doubleValue = number.doubleValue
            guard control.accepts(doubleValue) else {
                let range = control.deltaRange
                throw CLIError.usage("Shot Picture delta for '\(key)' must be between \(range.lowerBound) and \(range.upperBound).")
            }
            parsed[control] = doubleValue == 0 ? nil : doubleValue
        }
        return parsed
    }

    private static func shotPayload(_ shot: ShotDescriptor, grade: Grade) throws -> [String: Any] {
        let delta = grade.shotGrades.pictureDelta(for: shot.sectionID)
        let match = grade.shotGrades.shotMatch(for: shot.sectionID)
        var payload: [String: Any] = [
            "index": shot.index,
            "sectionID": shot.sectionID.uuidString,
            "startSeconds": shot.startSeconds,
            "endSeconds": shot.endSeconds,
            "hasFreezeHold": shot.hasFreezeHold,
            "hasOverride": delta != nil || match != nil,
            "effectivePicture": try json(grade.effectivePicture(for: shot.sectionID, includeAutoBias: true)),
        ]
        if let delta {
            payload["pictureDelta"] = try json(delta)
        }
        if let match {
            payload["shotMatch"] = try json(match)
        }
        return payload
    }
}

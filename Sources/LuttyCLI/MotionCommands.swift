import CoreMedia
import Foundation
import LuttyCore

enum MotionCommands {
    enum Property: String, CaseIterable {
        case scale
        case panX = "pan-x"
        case panY = "pan-y"
        case rotation
        case opacity

        var valueRange: ClosedRange<Double> {
            switch self {
            case .scale: ClipMotion.scaleRange
            case .panX, .panY: ClipMotion.panRange
            case .rotation: ClipMotion.rotationRange
            case .opacity: ClipMotion.opacityRange
            }
        }

        static func parse(_ raw: String) throws -> Self {
            switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "scale": return .scale
            case "pan-x", "panx": return .panX
            case "pan-y", "pany": return .panY
            case "rotation", "rotation-degrees", "rotationdegrees": return .rotation
            case "opacity": return .opacity
            default:
                throw CLIError.usage("Property must be one of scale, pan-x, pan-y, rotation, opacity.")
            }
        }
    }

    static func run(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        let file = try state.item(command["file"])
        let url = URL(fileURLWithPath: file)
        guard GradeEngine.isVideo(url) else {
            throw CLIError.usage("Clip motion requires a video.")
        }

        var decision = state.decision(file)
        let before = decision.clipMotion ?? ClipMotion()
        var motion = before

        switch command.command.id {
        case "motion show":
            return (try payload(for: file, motion: motion), nil)

        case "motion preset":
            let preset = try parsePreset(command.arguments[0])
            if preset == .none {
                motion = ClipMotion()
            } else {
                let duration = await resolvedEditedDuration(for: url, decision: decision)
                let defaultPlayhead = file == state.current ? state.transport.time : 0.0
                let playhead = try command["playhead"].map {
                    try command.number($0, in: 0...86_400, label: "playhead")
                } ?? defaultPlayhead
                motion = ClipMotion.makePreset(preset, duration: duration, playhead: playhead)
            }

        case "motion keyframe set":
            let property = try Property.parse(command.arguments[0])
            guard let rawAt = command["at"] else {
                throw CLIError.usage("Specify --at SECONDS.")
            }
            guard let rawValue = command["value"] else {
                throw CLIError.usage("Specify --value NUMBER.")
            }
            let time = try command.number(rawAt, in: 0...86_400, label: "at")
            let value = try command.number(rawValue, in: property.valueRange, label: property.rawValue)
            let easing = try command["easing"].map(parseEasing) ?? .smooth
            switch property {
            case .scale: motion.scale.setKeyframe(at: time, value: value, easing: easing)
            case .panX: motion.panX.setKeyframe(at: time, value: value, easing: easing)
            case .panY: motion.panY.setKeyframe(at: time, value: value, easing: easing)
            case .rotation: motion.rotationDegrees.setKeyframe(at: time, value: value, easing: easing)
            case .opacity: motion.opacity.setKeyframe(at: time, value: value, easing: easing)
            }

        case "motion keyframe clear":
            if let rawProperty = command.arguments.first {
                let property = try Property.parse(rawProperty)
                switch property {
                case .scale: motion.scale.clear()
                case .panX: motion.panX.clear()
                case .panY: motion.panY.clear()
                case .rotation: motion.rotationDegrees.clear()
                case .opacity: motion.opacity.clear()
                }
                if !motion.hasKeyframes {
                    motion.preset = .none
                }
            } else {
                motion.scale.clear()
                motion.panX.clear()
                motion.panY.clear()
                motion.rotationDegrees.clear()
                motion.opacity.clear()
                motion.preset = .none
            }

        case "motion edge-clamp":
            let raw = command.arguments[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch raw {
            case "on", "true": motion.autoEdgeClamp = true
            case "off", "false": motion.autoEdgeClamp = false
            default:
                throw CLIError.usage("Edge clamp must be on or off.")
            }

        case "motion clear":
            motion = ClipMotion()

        default:
            throw CLIError.usage("Choose a motion command.")
        }

        let response = try payload(for: file, motion: motion)
        guard motion != before else { return (response, nil) }
        decision.clipMotion = (motion.isNeutral && motion.autoEdgeClamp) ? nil : motion
        var next = state
        next.decisions[file] = decision
        return (response, next)
    }

    private static func payload(for file: String, motion: ClipMotion) throws -> [String: Any] {
        [
            "file": file,
            "motion": try json(motion),
            "preset": motion.preset.rawValue,
            "autoEdgeClamp": motion.autoEdgeClamp,
            "hasKeyframes": motion.hasKeyframes,
            "isNeutral": motion.isNeutral,
            "keyframeTimes": motion.allKeyframeTimes,
        ]
    }

    private static func resolvedEditedDuration(for url: URL, decision: Decision) async -> Double {
        guard let sourceDuration = try? await GradeEngine.videoDuration(url),
              sourceDuration.isNumeric, sourceDuration.seconds > 0 else {
            return 3.0
        }
        if let timeline = decision.timeline {
            if let editedEnd = timeline.segments(sourceDuration: sourceDuration).last?.end,
               editedEnd.isFinite, editedEnd > 0.05 {
                return editedEnd
            }
        }
        return sourceDuration.seconds
    }

    private static func parsePreset(_ raw: String) throws -> ClipMotionPreset {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "none": return .none
        case "ken-burns-in", "kenburnsin": return .kenBurnsIn
        case "ken-burns-out", "kenburnsout": return .kenBurnsOut
        case "drift-left", "driftleft": return .driftLeft
        case "drift-right", "driftright": return .driftRight
        case "punch-in", "punchin": return .punchIn
        case "dynamic-zoom", "dynamiczoom": return .dynamicZoom
        default:
            throw CLIError.usage("Motion preset must be one of none, ken-burns-in, ken-burns-out, drift-left, drift-right, punch-in, dynamic-zoom.")
        }
    }

    private static func parseEasing(_ raw: String) throws -> KeyframeEasing {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "linear": return .linear
        case "ease-in", "easein": return .easeIn
        case "ease-out", "easeout": return .easeOut
        case "ease-in-out", "easeinout": return .easeInOut
        case "smooth": return .smooth
        case "hold": return .hold
        default:
            throw CLIError.usage("Easing must be one of linear, ease-in, ease-out, ease-in-out, smooth, hold.")
        }
    }
}

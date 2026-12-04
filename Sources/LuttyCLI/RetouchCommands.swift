import CoreImage
import Foundation
import LuttyCore

enum RetouchCommands {
    static func run(_ command: Invocation, state: WorkspaceState) throws -> (Any, WorkspaceState?) {
        let file = try state.item(command["file"])
        let source = URL(fileURLWithPath: file)
        guard GradeEngine.isStill(source) else { throw CLIError.usage("Choose a still image to retouch.") }
        let id = command.command.id
        var decision = state.decision(file)
        let original = decision.retouch ?? []
        var spots = original
        var result: [String: Any] = [:]
        switch id {
        case "picture retouch list":
            break
        case "picture retouch clear":
            spots = []
        case "picture retouch remove":
            spots.remove(at: try index(of: command.arguments[0], in: spots))
        case "picture retouch add", "picture retouch set":
            let add = id == "picture retouch add"
            guard !add || spots.count < RetouchSpot.maximumCount else {
                throw CLIError.usage("This image has reached its limit of \(RetouchSpot.maximumCount) retouch spots.")
            }
            let index = add ? nil : try Self.index(of: command.arguments[0], in: spots)
            let previous = index.map { spots[$0] }
            let spot = try makeSpot(command, source: source, decision: decision, previous: previous,
                                    avoiding: spots.filter { $0.id != previous?.id })
            if let index { spots[index] = spot } else { spots.append(spot) }
            result["spot"] = try json(spot)
            result["source"] = [spot.center.x + spot.sourceOffset.x, spot.center.y + spot.sourceOffset.y]
        default:
            throw CLIError.usage("Choose a retouch command.")
        }
        result["spots"] = try json(spots)
        guard spots != original else { return (result, nil) }
        decision.retouch = spots.isEmpty ? nil : spots
        var next = state
        next.decisions[file] = decision
        return (result, next)
    }

    private static func index(of argument: String, in spots: [RetouchSpot]) throws -> Int {
        guard let id = UUID(uuidString: argument), let index = spots.firstIndex(where: { $0.id == id }) else {
            throw CLIError.failed("E_RETOUCH", "Choose an existing retouch spot ID.")
        }
        return index
    }

    private static func makeSpot(_ command: Invocation, source: URL, decision: Decision, previous: RetouchSpot?,
                                 avoiding: [RetouchSpot]) throws -> RetouchSpot {
        let x = try number(command, "x", fallback: previous.map { Double($0.center.x) }, range: 0...1)
        let y = try number(command, "y", fallback: previous.map { Double($0.center.y) }, range: 0...1)
        let center = CGPoint(x: x, y: y)
        let radius = try number(command, "radius", fallback: previous?.radius, range: RetouchSpot.radiusRange)
        let feather = try number(command, "feather", fallback: previous?.feather ?? 0.4, range: 0...1)
        let opacity = try number(command, "opacity", fallback: previous?.opacity ?? 1, range: 0...1)
        let mode = try command["mode"].map { raw in
            guard let selected = RetouchSpot.Mode(rawValue: raw) else { throw CLIError.usage("Choose heal or clone.") }
            return selected
        } ?? previous?.mode ?? .heal
        guard (command["source-x"] == nil) == (command["source-y"] == nil) else {
            throw CLIError.usage("Give both --source-x and --source-y.")
        }
        guard let revision = UnifyFileFingerprint.resolved(source) else {
            throw CLIError.failed("E_MEDIA", "Could not read the source image.")
        }
        let engine = GradeEngine()
        let input = InputProfile(rawValue: decision.input)?.supported(for: source) ?? .display
        let image = try engine.openStill(source, lensCorrection: decision.geometry?.rawLensCorrection ?? true, input: input)
        func spot(at offset: CGPoint) throws -> RetouchSpot {
            let spot = try RetouchSpot(id: previous?.id ?? UUID(), mode: mode, center: center, radius: radius,
                                       feather: feather, opacity: opacity, sourceOffset: offset)
            try engine.validateRetouchDonor(spot, in: image)
            return spot
        }
        let selected: RetouchSpot
        if let donorX = command["source-x"], let donorY = command["source-y"] {
            let sx = try command.number(donorX, in: 0...1, label: "source-x")
            let sy = try command.number(donorY, in: 0...1, label: "source-y")
            do {
                selected = try spot(at: CGPoint(x: sx - x, y: sy - y))
            } catch {
                throw CLIError.failed("E_RETOUCH_SOURCE", error.localizedDescription)
            }
        } else if let previous, let retained = try? spot(at: previous.sourceOffset) {
            selected = retained
        } else {
            let candidates = try engine.retouchSourceOffsets(in: image, center: center, radius: radius,
                                                              mode: mode, avoiding: avoiding)
            guard let best = candidates.lazy.compactMap({ try? spot(at: $0) }).first else {
                throw CLIError.failed("E_RETOUCH_SOURCE", "No nearby patch fits. Supply --source-x and --source-y.")
            }
            selected = best
        }
        try Task.checkCancellation()
        guard revision == UnifyFileFingerprint.resolved(source) else {
            throw CLIError.failed("E_MEDIA", "The source image changed during retouching.")
        }
        return selected
    }

    private static func number(_ command: Invocation, _ name: String, fallback: Double?,
                               range: ClosedRange<Double>) throws -> Double {
        if let raw = command[name] { return try command.number(raw, in: range, label: name) }
        guard let fallback else { throw CLIError.usage("Provide --\(name).") }
        return fallback
    }
}

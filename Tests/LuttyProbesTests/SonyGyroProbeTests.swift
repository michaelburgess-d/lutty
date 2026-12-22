import CoreGraphics
import Foundation
import simd
import Testing
@testable import LuttyCore

// Compares gyro stabilisation with picture analysis on real clips and prints times, zooms and what a warp for every row
// could still gain. Runs only with LUTTY_GYRO_PROBE set to clips separated by colons. With LUTTY_GYRO_OUT set to a
// folder it also writes every solved warp there, so an independent tracker can measure what is left of the shake.

@Suite(.serialized, .timeLimit(.minutes(10)))
struct SonyGyroProbeTests {
    private static let environment = ProcessInfo.processInfo.environment

    @Test(.tags(.media), .mediaTest, .enabled(if: ProcessInfo.processInfo.environment["LUTTY_GYRO_PROBE"] != nil))
    func realClips() async throws {
        let clock = ContinuousClock()
        for path in (Self.environment["LUTTY_GYRO_PROBE"] ?? "").split(separator: ":") {
            let file = URL(fileURLWithPath: String(path)), name = file.deletingPathExtension().lastPathComponent
            var source = StabilisationCameraMotion.Source.none
            let probe = await clock.measure { source = await StabilisationCameraMotion.source(of: file) }
            print("GYRO \(name) \(source) in \(probe)")
            var tracks: [(String, StabilisationMotionTrack)] = []
            for (label, motion, shutter) in [("gyro", source, false), ("picture", .none, false), ("picture-rs", .none, true)] {
                guard label != "gyro" || source == .available else { continue }
                if label == "picture-rs", Self.environment["LUTTY_GYRO_SHUTTER"] == nil { continue }
                var track: StabilisationMotionTrack?
                let elapsed = try await clock.measure {
                    track = try await StabilisationAnalyzer.analyzeMotion(source: file, includeRollingShutter: shutter, motion: motion,
                                                                          progress: { _ in }, checkpoint: {})
                }
                guard let track else { continue }
                print("  \(label): \(track.frameCount) frames in \(elapsed), camera \(track.camera != nil), note \(track.motionNote ?? "none")")
                tracks.append((label, track))
            }
            if source == .available {
                var opened: StabilisationCameraMotion.Clip?
                let opening = try await clock.measure { opened = try await StabilisationCameraMotion.Clip(file) }
                guard let clip = opened else { continue }
                print("  opened in \(opening), rotation \(clip.geometry.orientation.b)")
                var motion: SonyCameraMotion?
                let reading = try await clock.measure { motion = try await SonyCameraMotion.read(file) }
                if let motion, let projection = SonyMotionProjection(motion, naturalSize: clip.naturalSize, geometry: clip.geometry) {
                    let left = motion.frames.indices.map { projection.frame($0).residual }.sorted()
                    print("  read in \(reading); a warp per row could move a point by up to \(left[left.count / 2]) px, at worst \(left.last ?? 0) px")
                }
                let track = try StabilisationCameraMotion.track(#require(motion), times: clip.times, duration: clip.duration,
                                                                naturalSize: clip.naturalSize, geometry: clip.geometry)
                if !tracks.contains(where: { $0.1.camera != nil }) { tracks.append(("gyro-forced", track)) }
                for pair in StabilisationMotionCheck.pairs(in: track) {
                    guard let camera = track.camera else { continue }
                    let right = camera[pair.lowerBound].homography(to: camera[pair.upperBound])
                    // The same data with the wrong sign must fail.
                    var wrong: StabilisationMotionCheck.Misalignment?
                    if let buffers = try clip.workFrames(at: [track.frameTimestamps[pair.lowerBound].cmTime, track.frameTimestamps[pair.upperBound].cmTime]) {
                        wrong = StabilisationMotionCheck.misalignment(from: .init(buffers[0]), to: .init(buffers[1]), by: right.inverse, in: track.sourceDimensions)
                    }
                    var seen: StabilisationMotionCheck.Misalignment?
                    let elapsed = try clock.measure { seen = try clip.misalignment(of: pair, track: track) }
                    print("  frames \(pair) move \(StabilisationMotionCheck.mean(right, matrix_identity_double3x3, in: track.sourceDimensions)) px:",
                          seen.map { "\($0.before) to \($0.after), \($0.explained)" } ?? "nothing to see", "wrong way \(wrong?.after ?? -1)", elapsed)
                }
            }
            var solutions: [String: [[Double]]] = [:]
            for (label, track) in tracks {
                for (setting, settings) in Self.settings(shutter: label == "picture-rs") {
                    var solution: StabilisationSolution?
                    let elapsed = clock.measure { solution = StabilisationSolver.solve(track: track, settings: settings, grade: Grade()) }
                    guard let solution else { continue }
                    print("  \(label) \(setting): zoom \(solution.minimumZoom), limited frames \(solution.clampedFrameCount), solved in \(elapsed)")
                    solutions["\(label) \(setting)"] = solution.segments.flatMap(\.warps).map { warp in
                        let h = warp.homography.transpose
                        return [h.columns.0, h.columns.1, h.columns.2].flatMap { [$0.x, $0.y, $0.z] } + [warp.rollingShutterShear, warp.zoom]
                    }
                }
            }
            if let folder = Self.environment["LUTTY_GYRO_OUT"] {
                let folder = URL(fileURLWithPath: folder)
                try JSONEncoder().encode(solutions).write(to: folder.appending(path: "\(name).warps.json"))
                if let camera = tracks.lazy.compactMap(\.1.camera).first {
                    try JSONEncoder().encode(camera).write(to: folder.appending(path: "\(name).camera.json"))
                }
            }
        }
    }

    private static func settings(shutter: Bool) -> [(String, StabilisationSettings)] {
        var all: [(String, StabilisationSettings)] = [
            ("smooth 50%", .init(enabled: true)), ("smooth 100%", .init(enabled: true, strength: 1)),
            ("smooth 100%, zoom 1.05", .init(enabled: true, strength: 1, maxZoom: 1.05)),
            ("tripod", .init(enabled: true, mode: .tripod)),
        ]
        if shutter { for index in all.indices { all[index].1.rollingShutter = .medium } }
        return all
    }
}

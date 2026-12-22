import CoreGraphics
import CoreMedia
import Foundation
import simd
import Testing
@testable import LuttyCore

/// Camera motion made up in code. Each test knows how the camera turned, works out where a point of the scene shows in
/// each frame, and checks what the track and the solver make of it.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct SonyCameraMotionTests {
    private static let size = CGSize(width: 1920, height: 1080)
    private static let focal = 1500.0

    private static func motion(_ count: Int, _ frame: (Int) -> [UInt8]) throws -> SonyCameraMotion {
        let builder = SonyCameraMotion.Builder()
        for index in 0..<count { try builder.add(SonyFrameMetadata(frame(index))) }
        return try builder.finish()
    }

    private static func track(_ motion: SonyCameraMotion, rate: Int32 = 25, orientation: CGAffineTransform = .identity) throws -> StabilisationMotionTrack {
        try StabilisationCameraMotion.track(motion, times: motion.frames.indices.map { CMTime(value: Int64($0), timescale: rate) },
                                            duration: CMTime(value: Int64(motion.frames.count), timescale: rate), naturalSize: size,
                                            geometry: VideoFrameGeometry(naturalSize: size, orientation: orientation))
    }

    /// Where the picture shows a direction of the scene, y up, when a camera that turned by `turn(time)` radians about
    /// `axis` read its rows one after another.
    private static func seen(_ direction: SIMD3<Double>, frame: Int, axis: SIMD3<Double>, readout: Double = 0.02,
                             turn: (Double) -> Double) -> CGPoint {
        var row = 0.5, point = SIMD2<Double>.zero
        for _ in 0..<20 {
            let time = Double(frame) / 25 + 0.01 + row * readout
            let ray = simd_quatd(angle: turn(time), axis: axis).inverse.act(direction)
            point = SIMD2(ray.x, ray.y) / ray.z * focal + SIMD2(960, 540)
            row = point.y / 1080
        }
        return CGPoint(x: point.x, y: 1080 - point.y)
    }

    private static func apply(_ matrix: simd_double3x3, _ point: CGPoint) -> CGPoint { StabilisationMath.project(matrix, point)! }
    private static func distance(_ a: CGPoint, _ b: CGPoint) -> Double { Double(hypot(a.x - b.x, a.y - b.y)) }

    /// Points across the picture, corners included.
    private static let directions: [SIMD3<Double>] = [-0.55, 0, 0.55].flatMap { x in [-0.3, 0, 0.3].map { SIMD3(x, $0, 1) } }

    @Test func axesHaveTheRightSigns() throws {
        // Two degrees a second about one gyro axis at a time, for one frame of 40 ms.
        let step = 2.0 / 25 * .pi / 180
        func delta(_ gyro: [Double]) throws -> StabilisationMotionTrack.FrameMotionDelta {
            try Self.track(Self.motion(4) { SonyFixture.motionFrame($0, focal: Self.focal, gyro: { _ in gyro }) }).deltas[2]
        }
        let pitch = try delta([2, 0, 0]), yaw = try delta([0, 2, 0]), roll = try delta([0, 0, 2])
        #expect(abs(pitch.dy - step * Self.focal) < 0.05 && abs(pitch.dx) < 0.05)
        #expect(abs(yaw.dx + step * Self.focal) < 0.05 && abs(yaw.dy) < 0.05)
        #expect(abs(roll.dAngle - step) < 1e-5 && abs(roll.dx) < 0.05 && abs(roll.dy) < 0.05)
    }

    @Test func sensorShiftMovesThePictureTheOtherWay() throws {
        // 5120 nm is one pixel. Two pixels right and one down in each frame, and a slow roll of the sensor.
        let track = try Self.track(Self.motion(4) {
            SonyFixture.motionFrame($0, focal: Self.focal, shift: { [2 * 5120 * 25 * $0, 5120 * 25 * $0] })
        })
        #expect(abs(track.deltas[2].dx + 2) < 0.01 && abs(track.deltas[2].dy - 1) < 0.01)
        let rolled = try Self.track(Self.motion(4) { SonyFixture.motionFrame($0, focal: Self.focal, roll: { $0 }) })
        #expect(abs(rolled.deltas[2].dAngle - 0.04 * .pi / 180) < 2e-5)
    }

    @Test func subtractsTheBiasTheCameraReports() throws {
        let still = try Self.track(Self.motion(25) { SonyFixture.motionFrame($0, bias: [0, -100, -1100]) })
        #expect(still.deltas.allSatisfy { abs($0.dx) < 1e-6 && abs($0.dAngle) < 1e-9 })
    }

    /// A brisk shake about each axis: every pair of frames must line up, corners included. That is exact when all rows
    /// are read at once. With a rolling shutter one matrix a frame leaves a small part.
    @Test(arguments: [SIMD3<Double>(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)], [0, 0.02])
    func framesLineUp(axis: SIMD3<Double>, readout: Double) throws {
        let amplitude = 0.6 * .pi / 180, speed = 2 * Double.pi * 3
        func turn(_ time: Double) -> Double { amplitude * sin(speed * time) }
        // The camera writes pitch with the opposite sign.
        let gyro = { (time: Double) -> [Double] in
            let rate = amplitude * speed * cos(speed * time) * 180 / .pi
            return [-axis.x * rate, axis.y * rate, axis.z * rate]
        }
        let track = try Self.track(Self.motion(12) { SonyFixture.motionFrame($0, focal: Self.focal, readout: readout, gyro: gyro) })
        let camera = try #require(track.camera)
        var moved = 0.0, worst = 0.0
        for direction in Self.directions {
            let points = (0..<11).map { Self.seen(direction, frame: $0, axis: axis, readout: readout, turn: turn) }
            for index in 1..<11 {
                moved = max(moved, Self.distance(points[index], points[index - 1]))
                worst = max(worst, Self.distance(points[index], Self.apply(camera[index - 1].homography(to: camera[index]), points[index - 1])))
            }
        }
        #expect(moved > 5)
        #expect(worst < (readout == 0 ? 0.08 : 0.12 * moved))
    }

    @Test func straightensARollingShutterSlant() throws {
        // A steady pan of 20° a second slants verticals by 20° × 20 ms, or 10 pixels.
        let motion = try Self.motion(6) { SonyFixture.motionFrame($0, focal: Self.focal, gyro: { _ in [0, 20, 0] }) }
        let camera = try #require(try Self.track(motion).camera)[3]
        func turn(_ time: Double) -> Double { 20 * .pi / 180 * time }
        let axis = SIMD3<Double>(0, 1, 0), facing = simd_quatd(angle: turn(3.0 / 25 + 0.02), axis: axis)
        let top = Self.seen(facing.act(SIMD3(0, -0.35, 1)), frame: 3, axis: axis, turn: turn)
        let bottom = Self.seen(facing.act(SIMD3(0, 0.35, 1)), frame: 3, axis: axis, turn: turn)
        #expect(abs(top.x - bottom.x) > 9)
        #expect(abs(Self.apply(camera.correction, top).x - Self.apply(camera.correction, bottom).x) < 2)
        // What one matrix leaves of this rather fast pan with a slow readout, at the worst corner.
        let projection = try #require(SonyMotionProjection(motion, naturalSize: Self.size, geometry: VideoFrameGeometry(naturalSize: Self.size, orientation: .identity)))
        #expect(projection.frame(3).residual < 1.5)
    }

    /// The rotation flag turns the picture, not the scene: the same clip gives the same corrections, turned.
    @Test(arguments: [CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0), CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 1920, ty: 1080)])
    func followsTheRotationFlag(orientation: CGAffineTransform) throws {
        let motion = try Self.motion(6) { SonyFixture.motionFrame($0, focal: Self.focal, gyro: { [3 * sin(9 * $0), 4 * cos(7 * $0), 5 * sin(8 * $0)] }) }
        let flat = try #require(try Self.track(motion).camera), turned = try Self.track(motion, orientation: orientation)
        let camera = try #require(turned.camera)
        let geometry = VideoFrameGeometry(naturalSize: Self.size, orientation: orientation)
        #expect(turned.sourceDimensions == geometry.bounds.size)
        for point in [CGPoint(x: 100, y: 200), CGPoint(x: 1700, y: 900), CGPoint(x: 960, y: 40)] {
            let expected = Self.apply(flat[1].homography(to: flat[4]), point).applying(geometry.orientation)
            #expect(Self.distance(Self.apply(camera[1].homography(to: camera[4]), point.applying(geometry.orientation)), expected) < 1e-6)
        }
    }

    // MARK: Solver

    private static let pan = 6.0 * .pi / 180
    private static func shake(_ time: Double) -> Double { 0.25 * .pi / 180 * sin(2 * .pi * 4 * time) }
    private static func shakenPan() throws -> StabilisationMotionTrack {
        try track(motion(75) { SonyFixture.motionFrame($0, focal: focal, gyro: { time in
            [0, (pan + 0.25 * .pi / 180 * 2 * .pi * 4 * cos(2 * .pi * 4 * time)) * 180 / .pi, 0]
        }) })
    }

    /// How much a scene point's speed changes from frame to frame: zero for a perfectly even pan.
    private static func unevenness(_ solution: StabilisationSolution?, middle: Double = pan * 1.5,
                                   turn: (Double) -> Double = { pan * $0 + shake($0) }) -> Double {
        let direction = simd_quatd(angle: middle, axis: SIMD3(0, 1, 0)).act(SIMD3(0.1, 0.25, 1))
        let points = (20..<55).map { index -> CGPoint in
            let point = seen(direction, frame: index, axis: SIMD3(0, 1, 0), turn: turn)
            return solution.map { apply($0.segments[0].warps[index].homography, point) } ?? point
        }
        let speeds = zip(points.dropFirst(), points).map { $0.x - $1.x }
        return sqrt(zip(speeds.dropFirst(), speeds).map { pow(Double($0 - $1), 2) }.reduce(0, +) / Double(speeds.count - 1))
    }

    @Test func smoothTakesOutShakeAndKeepsThePan() throws {
        let track = try Self.shakenPan()
        let solution = StabilisationSolver.solve(track: track, settings: .init(enabled: true, strength: 0.7), grade: Grade())
        #expect(Self.unevenness(nil) > 3)
        #expect(Self.unevenness(solution) < 0.03 * Self.unevenness(nil))
        #expect(solution.clampedFrameCount == 0 && solution.minimumZoom < 1.05)
        // The pan is still there: the middle of the clip barely moves.
        let middle = Self.apply(solution.segments[0].warps[37].homography, CGPoint(x: 960, y: 540))
        #expect(Self.distance(middle, CGPoint(x: 960, y: 540)) < 15)
        // The rolling shutter is corrected by the homography alone.
        #expect(solution.segments[0].warps.allSatisfy { $0.rollingShutterShear == 0 })
        #expect(track.includesRollingShutter)
    }

    @Test func respectsStrengthZoomAndFraming() throws {
        let track = try Self.track(Self.motion(75) { SonyFixture.motionFrame($0, focal: Self.focal, gyro: { time in
            [0, 12 * cos(2 * .pi * 1.1 * time) + 6 * cos(2 * .pi * 5 * time), 0]
        }) })
        let off = StabilisationSolver.solve(track: track, settings: .init(enabled: true, strength: 0), grade: Grade())
        #expect(off.segments[0].warps.allSatisfy(\.isIdentity) && off.minimumZoom == 1)
        let full = StabilisationSolver.solve(track: track, settings: .init(enabled: true, strength: 1, framing: .keepFullFrame), grade: Grade())
        #expect(full.minimumZoom == 1 && full.clampedFrameCount == 0)

        let tight = StabilisationSolver.solve(track: track, settings: .init(enabled: true, strength: 1, maxZoom: 1.05), grade: Grade())
        #expect(tight.clampedFrameCount > 0 && tight.minimumZoom <= 1.05)
        // What does not fit follows the camera, but without its shake.
        func turn(_ time: Double) -> Double {
            (12 * sin(2 * .pi * 1.1 * time) / 1.1 + 6 * sin(2 * .pi * 5 * time) / 5) / 360
        }
        #expect(Self.unevenness(tight, middle: 0, turn: turn) < 0.5 * Self.unevenness(nil, middle: 0, turn: turn))
        // No edge of the source may come inside the frame.
        for warp in tight.segments[0].warps {
            let back = (StabilisationMath.translation(960, 540) * StabilisationMath.scale(warp.zoom, warp.zoom)
                * StabilisationMath.translation(-960, -540) * warp.homography).inverse
            for corner in [CGPoint.zero, CGPoint(x: 1920, y: 0), CGPoint(x: 0, y: 1080), CGPoint(x: 1920, y: 1080)] {
                #expect(CGRect(origin: .zero, size: Self.size).contains(Self.apply(back, corner)))
            }
        }
    }

    @Test func tripodHoldsTheReferenceFrame() throws {
        let track = try Self.track(Self.motion(50) { SonyFixture.motionFrame($0, focal: Self.focal, gyro: { [2 * cos(20 * $0), 3 * sin(15 * $0), 1] }) })
        let solution = StabilisationSolver.solve(track: track, settings: .init(enabled: true, mode: .tripod, framing: .keepFullFrame), grade: Grade())
        let camera = try #require(track.camera), point = CGPoint(x: 1500, y: 300)
        for index in [1, 20, 49] {
            let moved = Self.apply(camera[0].homography(to: camera[index]), point)
            #expect(Self.distance(Self.apply(solution.segments[0].warps[index].homography, moved), point) < 0.01)
        }
    }

    @Test func pictureTracksKeepTheirOwnPath() throws {
        // The same movement without the camera's data goes through the similarity solver, as before.
        let measured = try Self.shakenPan()
        let picture = StabilisationMotionTrack(sourceDimensions: measured.sourceDimensions, frameTimestamps: measured.frameTimestamps, deltas: measured.deltas)
        let solution = StabilisationSolver.solve(track: picture, settings: .init(enabled: true), grade: Grade())
        #expect(!picture.includesRollingShutter)
        #expect(solution.segments[0].warps.allSatisfy { $0.homography.columns.0.z == 0 && $0.homography.columns.1.z == 0 })
    }

    // MARK: Fallback

    @Test func saysWhyTheDataCannotBeUsed() throws {
        func failure(_ frame: [UInt8]) -> SonyCameraMotion.Failure? {
            do {
                try SonyCameraMotion.Builder().add(SonyFrameMetadata(frame))
                return nil
            } catch { return error as? SonyCameraMotion.Failure }
        }
        #expect(failure(SonyFixture.motionFrame(0)) == nil)
        #expect(failure(SonyFixture.motionFrame(0, leaving: [0xE43B])) == .notRecorded)
        #expect(failure(SonyFixture.motionFrame(0, leaving: [0xE410])) == .noFocalLength)
        #expect(failure(SonyFixture.motionFrame(0, axes: "0431")) == .unknownFormat)
        for tag in [0xE405, 0xE407, 0xE409, 0xE40A, 0xE40C, 0xE40E, 0xE40F, 0xE450] as [UInt16] {
            #expect(failure(SonyFixture.motionFrame(0, leaving: [tag])) == .unknownFormat)
        }
        // The rate cannot change within a clip, and every frame needs its data.
        #expect(throws: SonyCameraMotion.Failure.unknownFormat) { try Self.motion(3) { SonyFixture.motionFrame($0, rate: $0 < 2 ? 25 : 50) } }
        let motion = try Self.motion(4) { SonyFixture.motionFrame($0) }
        #expect(throws: SonyCameraMotion.Failure.incomplete) {
            try StabilisationCameraMotion.track(motion, times: [.zero], duration: .zero, naturalSize: Self.size,
                                                geometry: VideoFrameGeometry(naturalSize: Self.size, orientation: .identity))
        }
    }

    @Test func comparesTheTrackWithThePicture() throws {
        let track = try Self.shakenPan(), camera = try #require(track.camera)
        let pairs = StabilisationMotionCheck.pairs(in: track)
        #expect((3...6).contains(pairs.count) && pairs.allSatisfy { $0.count == 3 && camera.indices.contains($0.upperBound) })
        #expect(StabilisationMotionCheck.pairs(in: .init(sourceDimensions: Self.size, frameTimestamps: [], deltas: [])).isEmpty)

        // A soft pattern, and the same one as the camera data moves it.
        let pair = try #require(pairs.first), predicted = camera[pair.lowerBound].homography(to: camera[pair.upperBound])
        func frame(_ matrix: simd_double3x3) -> StabilisationMotionCheck.Luma {
            let back = matrix.inverse
            return .init(width: 320, height: 180, values: (0..<320 * 180).map { index in
                let point = Self.apply(back, CGPoint(x: (Double(index % 320) + 0.5) * 6, y: 1080 - (Double(index / 320) + 0.5) * 6))
                return Float(128 + 50 * sin(point.x / 45 + point.y / 90) + 40 * cos(point.y / 60 - point.x / 200))
            })
        }
        func error(_ moved: simd_double3x3, _ told: simd_double3x3) throws -> StabilisationMotionCheck.Misalignment {
            try #require(StabilisationMotionCheck.misalignment(from: frame(matrix_identity_double3x3), to: frame(moved), by: told, in: Self.size))
        }
        let right = try error(predicted, predicted)
        #expect(right.before > 1 && right.after < 0.1 && right.explained)
        #expect(try !error(predicted, predicted.inverse).explained)
        // The picture moves and the camera says it stood still, as when it slides along.
        #expect(try !error(StabilisationMath.translation(0, 30), matrix_identity_double3x3).explained)
        let blank = StabilisationMotionCheck.Luma(width: 320, height: 180, values: .init(repeating: 20, count: 320 * 180))
        #expect(StabilisationMotionCheck.misalignment(from: blank, to: blank, by: predicted, in: Self.size) == nil)

        #expect(StabilisationMotionCheck.accepts([]) && StabilisationMotionCheck.accepts([true, true, false]))
        #expect(!StabilisationMotionCheck.accepts([false]) && !StabilisationMotionCheck.accepts([true, false, false]))
    }

    @Test func cacheKeysTellTheSourcesApart() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
        try Data([1, 2, 3]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let fingerprint = try #require(SourceFingerprint(file))
        func digest(_ motion: StabilisationCameraMotion.Source) throws -> String {
            try StabilisationAnalyzer.cacheKey(for: fingerprint, includeRollingShutter: false, motion: motion).digest
        }
        #expect(try digest(.none) == digest(.unavailable("No data.")))
        #expect(try digest(.none) != digest(.available))
    }

    @Test func readsWhereAClipsMotionComesFrom() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        func source(_ clip: SonyFixture.Clip) async throws -> StabilisationCameraMotion.Source {
            try Data(clip.bytes).write(to: file)
            return await StabilisationCameraMotion.source(of: file)
        }
        let frames = (0..<3).map { SonyFixture.motionFrame($0) }
        #expect(try await source(.init(frames: frames)) == .available)
        #expect(try await source(.init(xml: SonyFixture.xml(gyro: "none"), frames: frames)) == .unavailable("This clip has no camera motion data."))
        #expect(try await source(.init(xml: SonyFixture.xml(capture: "100.00p"), frames: frames))
            == .unavailable("Slow & Quick clips have no camera motion data."))
        #expect(try await source(.init(brand: "isom", xml: nil, frames: [])) == .none)
    }

    @Test func tracksSurviveTheCache() throws {
        let track = try Self.shakenPan().noting("Because.")
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        #expect(try PropertyListDecoder().decode(StabilisationMotionTrack.self, from: encoder.encode(track)) == track)
        // A track saved before either field existed.
        let old = StabilisationMotionTrack(sourceDimensions: track.sourceDimensions, frameTimestamps: track.frameTimestamps, deltas: track.deltas)
        let decoded = try PropertyListDecoder().decode(StabilisationMotionTrack.self, from: encoder.encode(old))
        #expect(decoded.camera == nil && decoded.motionNote == nil)
    }
}
